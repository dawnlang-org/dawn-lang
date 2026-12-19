cuda_tile.module @m {
  entry @moe_route_mixtral_e8_k2(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %3 = make_tensor_view %2, shape = [64, 8], strides = [8, 1] : tensor_view<64x8xbf16, strides=[8, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x16), padding_value = neg_inf, tensor_view<64x8xbf16, strides=[8, 1]>, dim_map=[0, 1]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9 = load_view_tko weak %4[%5, %1] token=%0 : partition_view<tile=(1x16), padding_value = neg_inf, tensor_view<64x8xbf16, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x16xbf16>, token
    %10 = reshape %8 : tile<1x16xbf16> -> tile<16xbf16>
    %11 = ftof %10 rounding<nearest_even> : tile<16xbf16> -> tile<16xf32>
    %12 = reduce %11 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%13: tile<f32>, %14: tile<f32>) {
      %15 = maxf %13, %14 : tile<f32>
      yield %15 : tile<f32>
    }
    %16 = reshape %12 : tile<f32> -> tile<1xf32>
    %17 = broadcast %16 : tile<1xf32> -> tile<16xf32>
    %18 = subf %11, %17 rounding<nearest_even> : tile<16xf32>
    %19 = exp %18 : tile<16xf32>
    %20 = reduce %19 dim=0 identities=[0.0 : f32] : tile<16xf32> -> tile<f32> (%21: tile<f32>, %22: tile<f32>) {
      %23 = addf %21, %22 rounding<nearest_even> : tile<f32>
      yield %23 : tile<f32>
    }
    %24 = reshape %20 : tile<f32> -> tile<1xf32>
    %25 = broadcast %24 : tile<1xf32> -> tile<16xf32>
    %26 = divf %19, %25 rounding<nearest_even> : tile<16xf32>
    %27 = iota : tile<16xi32>
    %28 = constant <i32: 8> : tile<16xi32>
    %29 = cmpi less_than %27, %28, signed : tile<16xi32> -> tile<16xi1>
    %30 = constant <f32: -Infinity> : tile<16xf32>
    %31 = select %29, %26, %30 : tile<16xi1>, tile<16xf32>
    %32 = iota : tile<2xi32>
    %33 = constant <i32: 0> : tile<2xi32>
    %34 = constant <f32: 0.0> : tile<2xf32>
    %35 = reduce %31 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%36: tile<f32>, %37: tile<f32>) {
      %38 = maxf %36, %37 : tile<f32>
      yield %38 : tile<f32>
    }
    %39 = reshape %35 : tile<f32> -> tile<1xf32>
    %40 = broadcast %39 : tile<1xf32> -> tile<16xf32>
    %41 = cmpf equal ordered %31, %40 : tile<16xf32> -> tile<16xi1>
    %42 = constant <i32: 8> : tile<16xi32>
    %43 = select %41, %27, %42 : tile<16xi1>, tile<16xi32>
    %44 = reduce %43 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%45: tile<i32>, %46: tile<i32>) {
      %47 = mini %45, %46 signed : tile<i32>
      yield %47 : tile<i32>
    }
    %48 = reshape %44 : tile<i32> -> tile<1xi32>
    %49 = broadcast %48 : tile<1xi32> -> tile<16xi32>
    %50 = cmpi equal %27, %49, signed : tile<16xi32> -> tile<16xi1>
    %51 = constant <f32: -Infinity> : tile<16xf32>
    %52 = select %50, %51, %31 : tile<16xi1>, tile<16xf32>
    %53 = constant <i32: 0> : tile<2xi32>
    %54 = cmpi equal %32, %53, signed : tile<2xi32> -> tile<2xi1>
    %55 = reshape %44 : tile<i32> -> tile<1xi32>
    %56 = broadcast %55 : tile<1xi32> -> tile<2xi32>
    %57 = select %54, %56, %33 : tile<2xi1>, tile<2xi32>
    %58 = reshape %35 : tile<f32> -> tile<1xf32>
    %59 = broadcast %58 : tile<1xf32> -> tile<2xf32>
    %60 = select %54, %59, %34 : tile<2xi1>, tile<2xf32>
    %61 = reduce %52 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%62: tile<f32>, %63: tile<f32>) {
      %64 = maxf %62, %63 : tile<f32>
      yield %64 : tile<f32>
    }
    %65 = reshape %61 : tile<f32> -> tile<1xf32>
    %66 = broadcast %65 : tile<1xf32> -> tile<16xf32>
    %67 = cmpf equal ordered %52, %66 : tile<16xf32> -> tile<16xi1>
    %68 = constant <i32: 8> : tile<16xi32>
    %69 = select %67, %27, %68 : tile<16xi1>, tile<16xi32>
    %70 = reduce %69 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%71: tile<i32>, %72: tile<i32>) {
      %73 = mini %71, %72 signed : tile<i32>
      yield %73 : tile<i32>
    }
    %74 = reshape %70 : tile<i32> -> tile<1xi32>
    %75 = broadcast %74 : tile<1xi32> -> tile<16xi32>
    %76 = cmpi equal %27, %75, signed : tile<16xi32> -> tile<16xi1>
    %77 = constant <f32: -Infinity> : tile<16xf32>
    %78 = select %76, %77, %52 : tile<16xi1>, tile<16xf32>
    %79 = constant <i32: 1> : tile<2xi32>
    %80 = cmpi equal %32, %79, signed : tile<2xi32> -> tile<2xi1>
    %81 = reshape %70 : tile<i32> -> tile<1xi32>
    %82 = broadcast %81 : tile<1xi32> -> tile<2xi32>
    %83 = select %80, %82, %57 : tile<2xi1>, tile<2xi32>
    %84 = reshape %61 : tile<f32> -> tile<1xf32>
    %85 = broadcast %84 : tile<1xf32> -> tile<2xf32>
    %86 = select %80, %85, %60 : tile<2xi1>, tile<2xf32>
    %87 = reduce %86 dim=0 identities=[0.0 : f32] : tile<2xf32> -> tile<f32> (%88: tile<f32>, %89: tile<f32>) {
      %90 = addf %88, %89 rounding<nearest_even> : tile<f32>
      yield %90 : tile<f32>
    }
    %91 = reshape %87 : tile<f32> -> tile<1xf32>
    %92 = broadcast %91 : tile<1xf32> -> tile<2xf32>
    %93 = divf %86, %92 rounding<nearest_even> : tile<2xf32>
    %94 = reshape %83 : tile<2xi32> -> tile<1x2xi32>
    %95 = assume div_by<16>, %arg1 : tile<ptr<i32>>
    %96 = make_tensor_view %95, shape = [64, 2], strides = [2, 1] : tensor_view<64x2xi32, strides=[2, 1]>
    %97 = make_partition_view %96 : partition_view<tile=(1x2), padding_value = zero, tensor_view<64x2xi32, strides=[2, 1]>, dim_map=[0, 1]>
    %98, %99, %100 = get_tile_block_id : tile<i32>
    %101 = store_view_tko weak %94, %97[%5, %99] token=%0 : tile<1x2xi32>, partition_view<tile=(1x2), padding_value = zero, tensor_view<64x2xi32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %102 = reshape %93 : tile<2xf32> -> tile<1x2xf32>
    %103 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %104 = make_tensor_view %103, shape = [64, 2], strides = [2, 1] : tensor_view<64x2xf32, strides=[2, 1]>
    %105 = make_partition_view %104 : partition_view<tile=(1x2), padding_value = zero, tensor_view<64x2xf32, strides=[2, 1]>, dim_map=[0, 1]>
    %106 = store_view_tko weak %102, %105[%5, %99] token=%101 : tile<1x2xf32>, partition_view<tile=(1x2), padding_value = zero, tensor_view<64x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
