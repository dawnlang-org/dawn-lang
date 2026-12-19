cuda_tile.module @m {
  entry @fa_bwd_dq_d128_f16(%arg0: tile<ptr<f16>>, %arg1: tile<ptr<f16>>, %arg2: tile<ptr<f16>>, %arg3: tile<ptr<f16>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<f16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<f16>>
    %2 = make_tensor_view %1, shape = [8, 128, 128], strides = [16384, 128, 1] : tensor_view<8x128x128xf16, strides=[16384, 128, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11, %12 = get_tile_block_id : tile<i32>
    %13, %14 = load_view_tko weak %3[%6, %7, %11] token=%0 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x128xf16>, token
    %15 = reshape %13 : tile<1x32x128xf16> -> tile<32x128xf16>
    %16 = assume div_by<16>, %arg3 : tile<ptr<f16>>
    %17 = make_tensor_view %16, shape = [8, 128, 128], strides = [16384, 128, 1] : tensor_view<8x128x128xf16, strides=[16384, 128, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
    %19, %20 = load_view_tko weak %18[%6, %7, %11] token=%0 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x128xf16>, token
    %21 = reshape %19 : tile<1x32x128xf16> -> tile<32x128xf16>
    %22 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %23 = make_tensor_view %22, shape = [8, 2, 128], strides = [256, 128, 1] : tensor_view<8x2x128xf32, strides=[256, 128, 1]>
    %24 = make_partition_view %23 : partition_view<tile=(1x2x32), padding_value = zero, tensor_view<8x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>
    %25, %26 = load_view_tko weak %24[%6, %11, %7] token=%0 : partition_view<tile=(1x2x32), padding_value = zero, tensor_view<8x2x128xf32, strides=[256, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x2x32xf32>, token
    %27 = reshape %25 : tile<1x2x32xf32> -> tile<2x32xf32>
    %28 = constant <i32: 0> : tile<i32>
    %29 = constant <i32: 0> : tile<i32>
    %30 = extract %27[%29, %28] : tile<2x32xf32> -> tile<1x32xf32>
    %31 = reshape %30 : tile<1x32xf32> -> tile<32x1xf32>
    %32 = constant <i32: 1> : tile<i32>
    %33 = extract %27[%32, %28] : tile<2x32xf32> -> tile<1x32xf32>
    %34 = reshape %33 : tile<1x32xf32> -> tile<32x1xf32>
    %35, %36, %37 = get_tile_block_id : tile<i32>
    %38 = constant <i32: 32> : tile<i32>
    %39 = muli %35, %38 : tile<i32>
    %40 = reshape %39 : tile<i32> -> tile<1x1xi32>
    %41 = broadcast %40 : tile<1x1xi32> -> tile<32x1xi32>
    %42 = iota : tile<32xi32>
    %43 = reshape %42 : tile<32xi32> -> tile<32x1xi32>
    %44 = addi %41, %43 : tile<32x1xi32>
    %45 = iota : tile<1xi32>
    %46 = reshape %45 : tile<1xi32> -> tile<1x1xi32>
    %47 = broadcast %46 : tile<1x1xi32> -> tile<32x1xi32>
    %48 = constant <i32: 0> : tile<32x1xi32>
    %49 = muli %47, %48 : tile<32x1xi32>
    %50 = addi %44, %49 : tile<32x1xi32>
    %51, %52, %53 = get_tile_block_id : tile<i32>
    %54 = constant <i32: 1> : tile<i32>
    %55 = addi %51, %54 : tile<i32>
    %56 = constant <i32: 32> : tile<i32>
    %57 = muli %55, %56 : tile<i32>
    %58 = constant <i32: 0> : tile<i32>
    %59 = addi %57, %58 : tile<i32>
    %60 = constant <i32: 0> : tile<i32>
    %61 = maxi %59, %60 signed : tile<i32>
    %62 = constant <i32: 31> : tile<i32>
    %63 = addi %61, %62 : tile<i32>
    %64 = constant <i32: 32> : tile<i32>
    %65 = divi %63, %64 signed : tile<i32>
    %66 = constant <i32: 4> : tile<i32>
    %67 = mini %66, %65 signed : tile<i32>
    %68 = constant <f32: 0.0> : tile<32x128xf32>
    %69 = constant <i32: 1> : tile<i32>
    %70 = for %71 in (%28 to %67, step %69) : tile<i32> iter_values(%72 = %68) -> (tile<32x128xf32>) {
      %73 = assume div_by<16>, %arg1 : tile<ptr<f16>>
      %74 = make_tensor_view %73, shape = [1, 128, 128], strides = [16384, 128, 1] : tensor_view<1x128x128xf16, strides=[16384, 128, 1]>
      %75 = make_partition_view %74 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<1x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
      %76 = constant <i32: 8> : tile<i32>
      %77 = divi %6, %76 signed : tile<i32>
      %78, %79 = load_view_tko weak %75[%77, %71, %11] token=%0 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<1x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x128xf16>, token
      %80 = reshape %78 : tile<1x32x128xf16> -> tile<32x128xf16>
      %81 = assume div_by<16>, %arg2 : tile<ptr<f16>>
      %82 = make_tensor_view %81, shape = [1, 128, 128], strides = [16384, 128, 1] : tensor_view<1x128x128xf16, strides=[16384, 128, 1]>
      %83 = make_partition_view %82 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<1x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
      %84 = constant <i32: 8> : tile<i32>
      %85 = divi %6, %84 signed : tile<i32>
      %86, %87 = load_view_tko weak %83[%85, %71, %11] token=%0 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<1x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x128xf16>, token
      %88 = reshape %86 : tile<1x32x128xf16> -> tile<32x128xf16>
      %89 = permute %80 [1, 0] : tile<32x128xf16> -> tile<128x32xf16>
      %90 = constant <f32: 0.0> : tile<32x32xf32>
      %91 = mmaf %15, %89, %90 : tile<32x128xf16>, tile<128x32xf16>, tile<32x32xf32>
      %92 = constant <f32: 0.127517431974411> : tile<32x32xf32>
      %93 = mulf %91, %92 rounding<nearest_even> : tile<32x32xf32>
      %94 = constant <i32: 32> : tile<i32>
      %95 = muli %71, %94 : tile<i32>
      %96 = reshape %95 : tile<i32> -> tile<1x1xi32>
      %97 = broadcast %96 : tile<1x1xi32> -> tile<1x32xi32>
      %98 = iota : tile<1xi32>
      %99 = reshape %98 : tile<1xi32> -> tile<1x1xi32>
      %100 = broadcast %99 : tile<1x1xi32> -> tile<1x32xi32>
      %101 = constant <i32: 0> : tile<1x32xi32>
      %102 = muli %100, %101 : tile<1x32xi32>
      %103 = addi %97, %102 : tile<1x32xi32>
      %104 = iota : tile<32xi32>
      %105 = reshape %104 : tile<32xi32> -> tile<1x32xi32>
      %106 = addi %103, %105 : tile<1x32xi32>
      %107 = constant <i32: 128> : tile<1x32xi32>
      %108 = cmpi less_than %106, %107, signed : tile<1x32xi32> -> tile<1x32xi1>
      %109 = constant <i32: 0> : tile<32x1xi32>
      %110 = addi %50, %109 : tile<32x1xi32>
      %111 = broadcast %106 : tile<1x32xi32> -> tile<32x32xi32>
      %112 = broadcast %110 : tile<32x1xi32> -> tile<32x32xi32>
      %113 = cmpi less_than_or_equal %111, %112, signed : tile<32x32xi32> -> tile<32x32xi1>
      %114 = broadcast %108 : tile<1x32xi1> -> tile<32x32xi1>
      %115 = constant <i1: 0> : tile<32x32xi1>
      %116 = select %114, %113, %115 : tile<32x32xi1>, tile<32x32xi1>
      %117 = constant <f32: -Infinity> : tile<32x32xf32>
      %118 = select %116, %93, %117 : tile<32x32xi1>, tile<32x32xf32>
      %119 = broadcast %31 : tile<32x1xf32> -> tile<32x32xf32>
      %120 = subf %118, %119 rounding<nearest_even> : tile<32x32xf32>
      %121 = exp2 %120 flush_to_zero : tile<32x32xf32>
      %122 = permute %88 [1, 0] : tile<32x128xf16> -> tile<128x32xf16>
      %123 = constant <f32: 0.0> : tile<32x32xf32>
      %124 = mmaf %21, %122, %123 : tile<32x128xf16>, tile<128x32xf16>, tile<32x32xf32>
      %125 = broadcast %34 : tile<32x1xf32> -> tile<32x32xf32>
      %126 = subf %124, %125 rounding<nearest_even> : tile<32x32xf32>
      %127 = mulf %121, %126 rounding<nearest_even> : tile<32x32xf32>
      %128 = ftof %127 rounding<nearest_even> : tile<32x32xf32> -> tile<32x32xf16>
      %129 = mmaf %128, %80, %72 : tile<32x32xf16>, tile<32x128xf16>, tile<32x128xf32>
      continue %129 : tile<32x128xf32>
    }
    %130 = constant <f32: 0.0883883461356163> : tile<32x128xf32>
    %131 = mulf %70, %130 rounding<nearest_even> : tile<32x128xf32>
    %132 = ftof %131 rounding<nearest_even> : tile<32x128xf32> -> tile<32x128xf16>
    %133 = reshape %132 : tile<32x128xf16> -> tile<1x32x128xf16>
    %134 = assume div_by<16>, %arg5 : tile<ptr<f16>>
    %135 = make_tensor_view %134, shape = [8, 128, 128], strides = [16384, 128, 1] : tensor_view<8x128x128xf16, strides=[16384, 128, 1]>
    %136 = make_partition_view %135 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>
    %137 = store_view_tko weak %133, %136[%6, %7, %11] token=%0 : tile<1x32x128xf16>, partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x128x128xf16, strides=[16384, 128, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
