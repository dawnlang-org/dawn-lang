cuda_tile.module @m {
  entry @fp8_fa_g8_sm100_direct_acc_bf16(%arg0: tile<ptr<f8E4M3FN>>, %arg1: tile<ptr<f8E4M3FN>>, %arg2: tile<ptr<f8E4M3FN>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<i32>) optimization_hints=<sm_100 = {num_cta_in_cga = 2}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<f8E4M3FN>>
    %3 = make_tensor_view %2, shape = [8, 256, 128], strides = [32768, 128, 1] : tensor_view<8x256x128xf8E4M3FN, strides=[32768, 128, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<8x256x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9, %10 = get_tile_block_id : tile<i32>
    %11, %12, %13 = get_tile_block_id : tile<i32>
    %14, %15 = load_view_tko weak %4[%7, %8, %12] token=%0 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<8x256x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x128xf8E4M3FN>, token
    %16 = reshape %14 : tile<1x128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
    %17 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %18 = offset %17, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [8, 2], strides = [2, 1] : tensor_view<8x2xf32, strides=[2, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(1x1), padding_value = zero, tensor_view<8x2xf32, strides=[2, 1]>, dim_map=[0, 1]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24, %25 = load_view_tko weak %20[%23, %1] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<8x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %26 = reshape %24 : tile<1x1xf32> -> tile<f32>
    %27 = constant <i32: 1> : tile<i32>
    %28, %29 = load_view_tko weak %20[%23, %27] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<8x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %30 = reshape %28 : tile<1x1xf32> -> tile<f32>
    %31 = constant <f32: 1.4426950216293335> : tile<f32>
    %32 = mulf %26, %31 rounding<nearest_even> : tile<f32>
    %33 = constant <f32: 0.00390625> : tile<f32>
    %34 = mulf %30, %33 rounding<nearest_even> : tile<f32>
    %35 = assume div_by<16>, %arg1 : tile<ptr<f8E4M3FN>>
    %36 = make_tensor_view %35, shape = [2, %arg5, 128], strides = [32768, 128, 1] : tile<i32> -> tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %38 = assume div_by<16>, %arg2 : tile<ptr<f8E4M3FN>>
    %39 = make_tensor_view %38, shape = [2, %arg5, 128], strides = [32768, 128, 1] : tile<i32> -> tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>
    %40 = make_partition_view %39 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %41, %42, %43 = get_index_space_shape %37 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]> -> tile<i32>
    %44 = constant <i32: 1> : tile<i32>
    %45 = subi %arg5, %44 : tile<i32>
    %46 = constant <f32: 0.0> : tile<128x128xf32>
    %47 = constant <f32: 0.0> : tile<128x128xf32>
    %48 = constant <f32: -Infinity> : tile<128x1xf32>
    %49 = constant <f32: 0.0> : tile<128x1xf32>
    %50 = constant <i32: 1> : tile<i32>
    %51, %52, %53 = for %54 in (%1 to %42, step %50) : tile<i32> iter_values(%55 = %48, %56 = %49, %57 = %47) -> (tile<128x1xf32>, tile<128x1xf32>, tile<128x128xf32>) {
      %58 = constant <i32: 4> : tile<i32>
      %59 = divi %7, %58 signed : tile<i32>
      %60, %61 = load_view_tko weak %37[%59, %54, %12] token=%0 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x128xf8E4M3FN>, token
      %62 = reshape %60 : tile<1x128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %63 = permute %62 [1, 0] : tile<128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %64 = mmaf %16, %63, %46 : tile<128x128xf8E4M3FN>, tile<128x128xf8E4M3FN>, tile<128x128xf32>
      %65 = reshape %32 : tile<f32> -> tile<1x1xf32>
      %66 = broadcast %65 : tile<1x1xf32> -> tile<128x128xf32>
      %67 = mulf %64, %66 rounding<nearest_even> : tile<128x128xf32>
      %68 = constant <i32: 128> : tile<i32>
      %69 = muli %54, %68 : tile<i32>
      %70 = reshape %69 : tile<i32> -> tile<1x1xi32>
      %71 = broadcast %70 : tile<1x1xi32> -> tile<128x128xi32>
      %72 = iota : tile<128xi32>
      %73 = reshape %72 : tile<128xi32> -> tile<128x1xi32>
      %74 = broadcast %73 : tile<128x1xi32> -> tile<128x128xi32>
      %75 = constant <i32: 0> : tile<128x128xi32>
      %76 = muli %74, %75 : tile<128x128xi32>
      %77 = addi %71, %76 : tile<128x128xi32>
      %78 = iota : tile<128xi32>
      %79 = reshape %78 : tile<128xi32> -> tile<1x128xi32>
      %80 = broadcast %79 : tile<1x128xi32> -> tile<128x128xi32>
      %81 = addi %77, %80 : tile<128x128xi32>
      %82 = reshape %45 : tile<i32> -> tile<1x1xi32>
      %83 = broadcast %82 : tile<1x1xi32> -> tile<128x128xi32>
      %84 = cmpi less_than_or_equal %81, %83, signed : tile<128x128xi32> -> tile<128x128xi1>
      %85 = constant <f32: -Infinity> : tile<128x128xf32>
      %86 = select %84, %67, %85 : tile<128x128xi1>, tile<128x128xf32>
      %87 = reduce %86 dim=1 identities=[-Infinity : f32] : tile<128x128xf32> -> tile<128xf32> (%88: tile<f32>, %89: tile<f32>) {
        %90 = maxf %88, %89 : tile<f32>
        yield %90 : tile<f32>
      }
      %91 = reshape %87 : tile<128xf32> -> tile<128x1xf32>
      %92 = maxf %55, %91 : tile<128x1xf32>
      %93 = broadcast %92 : tile<128x1xf32> -> tile<128x128xf32>
      %94 = subf %86, %93 rounding<nearest_even> : tile<128x128xf32>
      %95 = exp2 %94 flush_to_zero : tile<128x128xf32>
      %96 = subf %55, %92 rounding<nearest_even> : tile<128x1xf32>
      %97 = exp2 %96 flush_to_zero : tile<128x1xf32>
      %98 = reduce %95 dim=1 identities=[0.0 : f32] : tile<128x128xf32> -> tile<128xf32> (%99: tile<f32>, %100: tile<f32>) {
        %101 = addf %99, %100 rounding<nearest_even> : tile<f32>
        yield %101 : tile<f32>
      }
      %102 = reshape %98 : tile<128xf32> -> tile<128x1xf32>
      %103 = mulf %56, %97 rounding<nearest_even> : tile<128x1xf32>
      %104 = addf %103, %102 rounding<nearest_even> : tile<128x1xf32>
      %105 = constant <f32: 256.0> : tile<128x128xf32>
      %106 = mulf %95, %105 rounding<nearest_even> : tile<128x128xf32>
      %107 = ftof %106 rounding<nearest_even> : tile<128x128xf32> -> tile<128x128xf8E4M3FN>
      %108 = constant <i32: 4> : tile<i32>
      %109 = divi %7, %108 signed : tile<i32>
      %110, %111 = load_view_tko weak %40[%109, %54, %12] token=%0 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<2x?x128xf8E4M3FN, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x128x128xf8E4M3FN>, token
      %112 = reshape %110 : tile<1x128x128xf8E4M3FN> -> tile<128x128xf8E4M3FN>
      %113 = broadcast %97 : tile<128x1xf32> -> tile<128x128xf32>
      %114 = mulf %57, %113 rounding<nearest_even> : tile<128x128xf32>
      %115 = mmaf %107, %112, %114 : tile<128x128xf8E4M3FN>, tile<128x128xf8E4M3FN>, tile<128x128xf32>
      continue %92, %104, %115 : tile<128x1xf32>, tile<128x1xf32>, tile<128x128xf32>
    }
    %116 = broadcast %52 : tile<128x1xf32> -> tile<128x128xf32>
    %117 = divf %53, %116 rounding<approx> flush_to_zero : tile<128x128xf32>
    %118 = reshape %34 : tile<f32> -> tile<1x1xf32>
    %119 = broadcast %118 : tile<1x1xf32> -> tile<128x128xf32>
    %120 = mulf %117, %119 rounding<nearest_even> : tile<128x128xf32>
    %121 = ftof %120 rounding<nearest_even> : tile<128x128xf32> -> tile<128x128xbf16>
    %122 = reshape %121 : tile<128x128xbf16> -> tile<1x128x128xbf16>
    %123 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %124 = make_tensor_view %123, shape = [8, 256, 128], strides = [32768, 128, 1] : tensor_view<8x256x128xbf16, strides=[32768, 128, 1]>
    %125 = make_partition_view %124 : partition_view<tile=(1x128x128), padding_value = zero, tensor_view<8x256x128xbf16, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>
    %126 = store_view_tko weak %122, %125[%7, %8, %12] token=%0 : tile<1x128x128xbf16>, partition_view<tile=(1x128x128), padding_value = zero, tensor_view<8x256x128xbf16, strides=[32768, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
